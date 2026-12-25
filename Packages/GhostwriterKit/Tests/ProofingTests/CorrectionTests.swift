import Synchronization
import Testing
@testable import Proofing

@Suite struct TextEditDiffs {
    @Test func unchangedTextHasNoEdits() {
        #expect(TextEdit.edits(from: "All good here.", to: "All good here.").isEmpty)
    }

    @Test func aChangedWordIsOneEditAtItsPlace() {
        let edits = TextEdit.edits(from: "I think its fine", to: "I think it's fine")
        #expect(edits == [TextEdit(range: 8..<11, original: "its", replacement: "it's")])
    }

    @Test func punctuationStaysWithItsWord() {
        let edits = TextEdit.edits(from: "Hello world", to: "Hello, world")
        #expect(edits == [TextEdit(range: 0..<5, original: "Hello", replacement: "Hello,")])
    }

    @Test func neighbouringChangedWordsMergeIntoOneEdit() {
        let edits = TextEdit.edits(from: "vamos a ver hoy", to: "vamos haber hoy")
        #expect(edits == [TextEdit(range: 6..<11, original: "a ver", replacement: "haber")])
    }

    @Test func changedWordsOnTwoLinesStayTwoEdits() {
        let edits = TextEdit.edits(from: "see teh\nteh end", to: "see the\nthe end")
        #expect(edits.map(\.original) == ["teh", "teh"])
    }

    @Test func editsKeepPositionsInTheOriginal() {
        let edits = TextEdit.edits(from: "teh cat sat on teh mat", to: "the cat sat on the mat")
        #expect(edits.map(\.range) == [0..<3, 15..<18])
    }

    @Test func anAddedWordTakesInTheWordBeforeIt() {
        let edits = TextEdit.edits(from: "I went store.", to: "I went to the store.")
        #expect(edits.allSatisfy { !$0.range.isEmpty })
        #expect(TextEdit.apply(edits, to: "I went store.") == "I went to the store.")
    }

    @Test func applyingEveryEditGivesTheCorrection() {
        let pairs = [
            ("teh cat\n\n- sat on teh mat 🐈", "the cat\n\n- sat on the mat 🐈"),
            ("Hello  world", "Hello world"),
            ("i dont know", "I don't know."),
            ("one two three", "one three"),
            ("store is open", "The store is open"),
            ("a b", "a x b y"),
            ("", "Added"),
            ("ذهبت الى المدرسه", "ذهبت إلى المدرسة"),
        ]
        for (original, corrected) in pairs {
            let edits = TextEdit.edits(from: original, to: corrected)
            #expect(TextEdit.apply(edits, to: original) == corrected, "\(original)")
        }
    }

    @Test func applyingSomeEditsLeavesTheOthersAsWritten() {
        let edits = TextEdit.edits(from: "teh cat sat on teh mat", to: "the cat sat on the mat")
        #expect(TextEdit.apply([edits[1]], to: "teh cat sat on teh mat") == "teh cat sat on the mat")
    }

    @Test func invertingEditsRestoresTheOriginal() {
        let original = "teh cat sat on teh mat"
        let edits = TextEdit.edits(from: original, to: "the kitten sat on the mat")
        let corrected = TextEdit.apply(edits, to: original)
        #expect(TextEdit.apply(TextEdit.inverted(edits), to: corrected) == original)
    }
}

@Suite struct EditVerification {
    private static let edits = TextEdit.edits(from: "teh cat sat on teh mat", to: "the cat sat on the mat")

    @Test func keepsAnEditTheModelPrefersByTheMargin() async throws {
        let verified = try await EditVerifier(margin: 2).verify(Self.edits, in: "teh cat sat on teh mat", score: each { _, continuation in
            continuation.hasPrefix("the") ? -1 : -9
        })
        #expect(verified.accepted == Self.edits)
    }

    @Test func dropsAnEditBelowTheMargin() async throws {
        let verified = try await EditVerifier(margin: 2).verify(Self.edits, in: "teh cat sat on teh mat", score: each { before, continuation in
            guard before.isEmpty else { return continuation.hasPrefix("the") ? -5 : -4 }
            return continuation.hasPrefix("the") ? -1 : -9
        })
        #expect(verified.accepted == [Self.edits[0]])
        #expect(verified.margins == [8, -1])
    }

    @Test func scoresLaterEditsAfterTheEarlierOnesTheModelPrefers() async throws {
        let befores = Seen()
        _ = try await EditVerifier(margin: 2).verify(Self.edits, in: "teh cat sat on teh mat", score: each { before, continuation in
            await befores.add(before)
            return continuation.hasPrefix("the") ? -1 : -9
        })
        #expect(await befores.seen.last == "the cat sat on ")
    }

    @Test func comparesBothWordsWithTheSameTextAfter() async throws {
        let continuations = Seen()
        _ = try await EditVerifier(margin: 2).verify([Self.edits[1]], in: "teh cat sat on teh mat. Then it left.", score: each { _, continuation in
            await continuations.add(continuation)
            return 0
        })
        #expect(await continuations.seen == ["teh mat.", "the mat."])
    }

    @Test func aFailedScoreDropsTheEdit() async throws {
        struct Failure: Error {}
        let verified = try await EditVerifier(margin: 2).verify(Self.edits, in: "teh cat sat on teh mat", score: each { _, _ in throw Failure() })
        #expect(verified.accepted.isEmpty)
    }
}


@Suite struct EditVerificationContext {
    @Test func readsTheTextAfterAnEditOnlyUpToTheNextEdit() async throws {
        let edits = TextEdit.edits(from: "teh cat sat on teh mat", to: "the cat sat on the mat")
        let continuations = Seen()
        _ = try await EditVerifier(margin: 2).verify(edits, in: "teh cat sat on teh mat", score: each { _, continuation in
            await continuations.add(continuation)
            return 0
        })
        #expect(await continuations.seen.prefix(2) == ["teh cat sat on ", "the cat sat on "])
    }

    @Test func scoresALaterWordAfterTheEarlierPickAndBeforeTheNextWord() async throws {
        let text = Array("teh cat sat on teh mat")
        let words = [
            EditVerifier.Candidates(range: 0..<3, replacements: ["the"]),
            EditVerifier.Candidates(range: 15..<18, replacements: ["the"]),
        ]
        let reads = Seen()
        let edits = try await EditVerifier.best(of: words, in: text, textAfterLimit: 120, score: each { before, continuation in
            await reads.add(before + "|" + continuation)
            return continuation.hasPrefix("the") ? -1 : -5
        })
        #expect(edits.map(\.margin) == [4, 4])
        #expect(await reads.seen == [
            "|teh cat sat on ", "|the cat sat on ", "the cat sat on |teh mat", "the cat sat on |the mat",
        ])
    }

    @Test func aPickTheModelDoesNotPreferStaysOutOfTheContext() async throws {
        let text = Array("teh cat sat on teh mat")
        let words = [
            EditVerifier.Candidates(range: 0..<3, replacements: ["tea"]),
            EditVerifier.Candidates(range: 15..<18, replacements: ["the"]),
        ]
        let reads = Seen()
        let edits = try await EditVerifier.best(of: words, in: text, textAfterLimit: 120, score: each { before, continuation in
            await reads.add(before)
            return continuation.hasPrefix("the") ? -1 : continuation.hasPrefix("tea") ? -7 : -5
        })
        #expect(edits.map(\.margin) == [-2, 4])
        #expect(await reads.seen.last == "teh cat sat on ")
    }
}

private actor Seen {
    var seen: [String] = []
    func add(_ text: String) { seen.append(text) }
}

@Suite struct EditPlans {
    /// Plays the steps on a text with a caret, as an app would.
    private func play(_ steps: [EditStep], on text: String, caret: Int) -> (text: String, caret: Int) {
        var characters = Array(text)
        var caret = caret
        var selection = 0
        for step in steps {
            switch step {
            case .moveCaret(let offset):
                caret += offset
                selection = 0
            case .selectBackward(let count):
                selection = count
            case .insert(let replacement):
                characters.replaceSubrange((caret - selection)..<caret, with: Array(replacement))
                caret = caret - selection + replacement.count
                selection = 0
            case .deleteBackward:
                characters.removeSubrange((caret - max(selection, 1))..<caret)
                caret -= max(selection, 1)
                selection = 0
            }
            #expect(caret >= 0 && caret <= characters.count)
        }
        return (String(characters), caret)
    }

    @Test func makesEveryEditAroundTheCaret() {
        let original = "teh cat sat on teh mat and teh dog"
        let corrected = "the cat sat on the mat and the dog"
        let edits = TextEdit.edits(from: original, to: corrected)
        let result = play(EditPlan.steps(for: edits, caret: 22), on: original, caret: 22)
        #expect(result.text == corrected)
        #expect(result.caret == 22)
    }

    @Test func keepsTheCaretAfterTheSameWordWhenLengthsChange() {
        let original = "i dont know what"
        let edits = TextEdit.edits(from: original, to: "I don't know what")
        let result = play(EditPlan.steps(for: edits, caret: 11), on: original, caret: 11)
        #expect(result.text == "I don't know what")
        #expect(result.caret == 12)
    }

    @Test func aCaretInsideAnEditedWordEndsAfterIt() {
        let original = "see you tomorow"
        let edits = TextEdit.edits(from: original, to: "see you tomorrow")
        let result = play(EditPlan.steps(for: edits, caret: 11), on: original, caret: 11)
        #expect(result.caret == 16)
    }

    @Test func removedWordsAreDeleted() {
        let original = "one one two"
        let edits = TextEdit.edits(from: original, to: "one two")
        #expect(play(EditPlan.steps(for: edits, caret: 11), on: original, caret: 11).text == "one two")
    }

    @Test func editsAtTheCaretNeedNoMove() {
        let edits = TextEdit.edits(from: "hello teh", to: "hello the")
        #expect(EditPlan.steps(for: edits, caret: 9) == [.selectBackward(3), .insert("the")])
    }
}

@Suite struct CorrectionScopes {
    @Test func theSelectionIsTheScope() {
        let scope = CorrectionScope.resolve(textBefore: "a ", textAfter: " b", selectedText: "teh cat", limit: 100)
        #expect(scope == CorrectionScope(text: "teh cat", caret: 7, isSelection: true, sentenceStart: "a "))
    }

    @Test func aSelectionMidSentenceCarriesTheSentenceStart() {
        for before in ["", "Done. ", "Really?", "First line,\n", "تم؟ ", "Hi.   "] {
            #expect(CorrectionScope.resolve(textBefore: before, textAfter: "", selectedText: "teh cat", limit: 100)?.sentenceStart == "")
        }
        #expect(CorrectionScope.resolve(textBefore: "Done. I think, ", textAfter: "", selectedText: "teh cat", limit: 100)?.sentenceStart == "I think, ")
        #expect(CorrectionScope.resolve(textBefore: "One\nand tw", textAfter: "", selectedText: "o", limit: 100)?.sentenceStart == "and tw")
        let long = String(repeating: "word ", count: 60)
        let start = CorrectionScope.sentenceStart(before: long)
        #expect(start.count <= CorrectionScope.sentenceStartLimit && start.hasPrefix("word"))
    }

    @Test func takesTheWholeFieldWhenItFits() {
        let scope = CorrectionScope.resolve(textBefore: "Hi there,\n\nteh cat", textAfter: " sat.\nBye", selectedText: "", limit: 100)
        #expect(scope?.text == "Hi there,\n\nteh cat sat.\nBye")
        #expect(scope?.caret == 18)
    }

    @Test func growsFromTheCaretParagraphByWholeParagraphs() {
        let scope = CorrectionScope.resolve(
            textBefore: "aaaaaaaaaa\nbbbb\ncc", textAfter: "c\ndddd\neeeeeeeeee", selectedText: "", limit: 16
        )
        #expect(scope?.text == "bbbb\nccc\ndddd")
        #expect(scope?.caret == 7)
    }

    @Test func leavesOutParagraphsCutByTheVisibleText() {
        let scope = CorrectionScope.resolve(
            textBefore: "partial first\nwhole", textAfter: " line\npartial last", selectedText: "", limit: 100,
            cutBefore: true, cutAfter: true
        )
        #expect(scope?.text == "whole line")
    }

    @Test func aParagraphLongerThanTheLimitHasNoScope() {
        #expect(CorrectionScope.resolve(textBefore: String(repeating: "a", count: 50), textAfter: "", selectedText: "", limit: 20) == nil)
    }
}

@MainActor @Suite struct Corrections {
    private let corrector = Corrector(proposedMargin: 2, spellingMargin: 2)

    @Test func keepsOnlyTheProposedEditsTheModelConfirms() async throws {
        let outcome = try await corrector.corrections(
            in: "I think its a nice car", language: "en",
            propose: { _ in "I think it's a nice automobile" },
            score: each { _, continuation in continuation.hasPrefix("it's") ? -1 : continuation.hasPrefix("automobile") ? -9 : -5 }
        )
        #expect(outcome.edits.map(\.replacement) == ["it's"])
    }

    @Test func addsSpellingFixesTheWritingModelMissed() async throws {
        let outcome = try await corrector.corrections(
            in: "I think its a nice car tomorow", language: "en",
            propose: { _ in "I think it's a nice car tomorow" },
            score: each { _, continuation in continuation.hasPrefix("it's") || continuation.hasPrefix("tomorrow") ? -1 : -9 }
        )
        #expect(outcome.edits.map(\.replacement) == ["it's", "tomorrow"])
    }

    @Test func anEditBothSourcesProposeNeedsASmallerMargin() async throws {
        let corrector = Corrector(proposedMargin: 3, spellingMargin: 3, agreedMargin: 0.5)
        let score = each { _, continuation in continuation.hasPrefix("tomorrow") ? -4 : -5 }
        let agreed = try await corrector.corrections(
            in: "see you tomorow", language: "en", propose: { _ in "see you tomorrow" }, score: score
        )
        #expect(agreed.edits.map(\.replacement) == ["tomorrow"])
        let alone = try await corrector.corrections(in: "see you tomorow", language: "en", propose: nil, score: score)
        #expect(alone.edits.isEmpty)
    }

    @Test func aWordWrittenOftenIsFixedOnlyWhenTheWritingModelAgrees() async throws {
        let corrector = Corrector(proposedMargin: 3, spellingMargin: 3, agreedMargin: 0.5)
        let score = each { _, continuation in continuation.hasPrefix("tomorrow") ? -4 : -5 }
        let agreed = try await corrector.corrections(
            in: "see you tomorow", language: "en", propose: { _ in "see you tomorrow" }, score: score, isKnownWord: { _ in true }
        )
        #expect(agreed.edits.map(\.replacement) == ["tomorrow"])
        let alone = try await corrector.corrections(
            in: "see you tomorow", language: "en", propose: nil, score: each { _, continuation in continuation.hasPrefix("tomorrow") ? -1 : -9 },
            isKnownWord: { _ in true }
        )
        #expect(alone.edits.isEmpty)
    }

    @Test func aProposedEditOverLongerTextIsDropped() async throws {
        let outcome = try await corrector.corrections(
            in: "Its fine. We met on monday and then we left early.", language: "en",
            propose: { _ in "It's fine." },
            // Deleting the rest leaves nothing to score after it, which reads as more likely than any text.
            score: each { _, continuation in continuation.hasPrefix("It's") || continuation.allSatisfy(\.isWhitespace) ? -1 : -9 }
        )
        #expect(outcome.edits.map(\.replacement) == ["It's"])
    }

    @Test func aProposerOnTheScoringModelRunsBeforeAnyScoring() async throws {
        let events = Mutex<[String]>([])
        _ = try await corrector.corrections(
            in: "see you tomorow", language: "en",
            propose: { text in
                events.withLock { $0.append("propose") }
                return text
            },
            score: each { _, _ in
                events.withLock { $0.append("score") }
                return -1
            },
            proposesFirst: true
        )
        #expect(events.withLock { $0.first } == "propose")
    }

    @Test func editsAreScoredAfterTheSentenceStart() async throws {
        let befores = Mutex<Set<String>>([])
        _ = try await corrector.corrections(
            in: "dont know", language: "en", propose: { _ in "don't know" },
            score: each { before, _ in
                befores.withLock { _ = $0.insert(before) }
                return -1
            },
            sentenceStart: "I really "
        )
        #expect(befores.withLock { $0 }.contains("I really "))
        #expect(befores.withLock { $0 }.allSatisfy { $0.hasPrefix("I really ") })
    }

    @Test func aFailingWritingModelLeavesTheSpellingFixes() async throws {
        struct Unsupported: Error {}
        let outcome = try await corrector.corrections(
            in: "see you tomorow", language: "en", propose: { _ in throw Unsupported() },
            score: each { _, continuation in continuation.hasPrefix("tomorrow") ? -1 : -9 }
        )
        #expect(outcome.edits.map(\.replacement) == ["tomorrow"])
        #expect(outcome.proposerError is Unsupported)
    }

    @Test func aTextThatCannotBeScoredDropsOnlyItsOwnEdit() async throws {
        let edits = TextEdit.edits(from: "teh cat sat on teh mat", to: "the cat sat on the mat")
        let score: EditVerifier.Score = { before, continuations in
            continuations.map { before.isEmpty && $0.hasPrefix("the") ? nil : $0.hasPrefix("the") ? -1 : -9 }
        }
        let verified = try await EditVerifier(margin: 2).verify(edits, in: "teh cat sat on teh mat", score: score)
        #expect(verified.margins == [nil, 8])
        let best = try await EditVerifier.best(
            of: [.init(range: 0..<3, replacements: ["the", "ten"]), .init(range: 15..<18, replacements: ["the"])],
            in: Array("teh cat sat on teh mat"), textAfterLimit: 120, score: score
        )
        #expect(best.map(\.edit.replacement) == ["ten", "the"])
        #expect(best.map(\.margin) == [0, 8])
    }

    @Test func leavesIgnoredAndKnownWordsAlone() async throws {
        let outcome = try await corrector.corrections(
            in: "Ask Lindqvist about teh plan tomorow", language: "en",
            propose: { _ in "Ask Lindquist about the plan tomorow" },
            score: each { _, continuation in
                ["Lindquist", "the", "tomorrow"].contains { continuation.hasPrefix($0) } ? -1 : -9
            },
            ignoredWords: ["lindqvist"], isKnownWord: { $0 == "tomorow" }
        )
        #expect(outcome.edits.map(\.replacement) == ["the"])
    }

    @Test func aMissingApostropheIsRestoredWithoutAMargin() async throws {
        let outcome = try await Corrector(proposedMargin: 3, spellingMargin: 3, agreedMargin: 0.5).corrections(
            in: "The new build doesnt open on my laptop.", language: "en",
            propose: { _ in "The new build doesn\u{2019}t open on my laptop." },
            score: each { _, continuation in continuation.hasPrefix("doesn\u{2019}t") || continuation.hasPrefix("doesn't") ? -4 : -5 },
            isKnownWord: { _ in true }
        )
        #expect(outcome.edits == [TextEdit(range: 14..<20, original: "doesnt", replacement: "doesn't")])
        #expect(outcome.counts.contractions == 1)
    }

    @Test func aWritingModelExpansionOfAContractionLosesToTheApostrophe() async throws {
        let outcome = try await corrector.corrections(
            in: "The new build doesnt open on my laptop.", language: "en",
            propose: { _ in "The new build does not open on my laptop." },
            score: each { _, continuation in continuation.hasPrefix("does not") ? -1 : -9 }
        )
        #expect(outcome.counts.keptProposed == 1)
        #expect(outcome.edits == [TextEdit(range: 14..<20, original: "doesnt", replacement: "doesn't")])
    }

    @Test func anExpansionBeforePunctuationLosesToTheApostrophe() async throws {
        let outcome = try await corrector.corrections(
            in: "It just doesnt.", language: "en", propose: { _ in "It just does not." },
            score: each { _, continuation in continuation.hasPrefix("does not") ? -1 : -9 }
        )
        #expect(outcome.edits == [TextEdit(range: 8..<14, original: "doesnt", replacement: "doesn't")])
    }

    @Test func aWritingModelEditOverMoreThanTheContractionWins() async throws {
        let outcome = try await corrector.corrections(
            in: "i dont know", language: "en", propose: { _ in "I don't know" },
            score: each { _, continuation in continuation.hasPrefix("I don't") ? -1 : -9 }
        )
        #expect(outcome.edits == [TextEdit(range: 0..<6, original: "i dont", replacement: "I don't")])
        #expect(outcome.counts.contractions == 0)
    }

    @Test func aWritingModelEditThatFixesMoreThanTheApostropheWins() async throws {
        let capitalised = try await corrector.corrections(
            in: "dont worry about it.", language: "en", propose: { _ in "Don't worry about it." },
            score: each { _, continuation in continuation.hasPrefix("Don't") ? -1 : -9 }
        )
        #expect(capitalised.edits.map(\.replacement) == ["Don't"])
        let agreement = try await corrector.corrections(
            in: "he dont care", language: "en", propose: { _ in "he doesn't care" },
            score: each { _, continuation in continuation.hasPrefix("doesn't") ? -1 : -9 }
        )
        #expect(agreement.edits.map(\.replacement) == ["doesn't"])
        #expect(agreement.counts.contractions == 0)
    }

    @Test func anIgnoredContractionIsLeftAlone() async throws {
        let outcome = try await corrector.corrections(
            in: "it doesnt open", language: "en", propose: nil, score: each { _, _ in -1 }, ignoredWords: ["doesnt"]
        )
        #expect(outcome.edits.isEmpty)
    }

    @Test func withoutTheSuggestionModelContractionsAreStillFixed() async throws {
        let outcome = try await corrector.corrections(in: "it doesnt open", language: "en", propose: nil, score: nil)
        #expect(outcome.edits.map(\.replacement) == ["doesn't"])
    }

    @Test func withoutTheSuggestionModelTheProposalStandsUnlessItRewrites() async throws {
        let kept = try await corrector.corrections(in: "I think its fine", language: "en", propose: { _ in "I think it's fine" }, score: nil)
        #expect(kept.edits.map(\.replacement) == ["it's"])
        let rewritten = try await corrector.corrections(
            in: "I think its fine", language: "en", propose: { _ in "Honestly, everything looks great to me" }, score: nil
        )
        #expect(rewritten.edits.isEmpty)
    }
}

@Suite struct CorrectionUndo {
    private let correction = Correction(
        scope: CorrectionScope(text: "teh cat sat on teh mat", caret: 14, isSelection: false),
        edits: TextEdit.edits(from: "teh cat sat on teh mat", to: "the cat sat on the mat")
    )

    @Test func undoesWhileTheTextIsAsTheCorrectionLeftIt() {
        let undo = correction.undo(textBefore: "Note: the cat sat on", textAfter: " the mat", selectedText: "")
        #expect(undo?.steps == EditPlan.steps(for: TextEdit.inverted(correction.edits), caret: 14))
        #expect(undo?.text == "the cat sat on the mat")
    }

    @Test func undoPutsTheCaretBackWhereItWas() {
        let inside = Correction(
            scope: CorrectionScope(text: "teh cat sat", caret: 1, isSelection: false),
            edits: TextEdit.edits(from: "teh cat sat", to: "the cat sat")
        )
        let undo = inside.undo(textBefore: "the", textAfter: " cat sat", selectedText: "")
        #expect(undo.map { EditPlayback.place($0.steps, in: $0.text, caret: $0.caret) }?.last == .moveCaret(by: -2, toUTF16: 1))
    }

    @Test func doesNotUndoOnceTheTextChanged() {
        #expect(correction.undo(textBefore: "the cat sat on!", textAfter: " the mat", selectedText: "") == nil)
        #expect(correction.undo(textBefore: "the cat sat on", textAfter: " the mat", selectedText: "cat") == nil)
    }
}

@Suite struct ArabicSpellingVariants {
    @Test func offersHamzaOnALeadingAlif() {
        #expect(SpellingVariants.variants(of: "اعطت") == ["أعطت", "إعطت"])
    }

    @Test func leavesTheDefiniteArticleAlone() {
        #expect(SpellingVariants.variants(of: "الكتاب").isEmpty)
    }

    @Test func swapsTheFinalLetterForms() {
        #expect(SpellingVariants.variants(of: "المدرسه") == ["المدرسة"])
        #expect(SpellingVariants.variants(of: "الى") == ["ألى", "إلى", "الي"])
        #expect(SpellingVariants.variants(of: "علي") == ["على"])
    }

    @Test func ignoresOtherScripts() {
        #expect(SpellingVariants.variants(of: "hello").isEmpty)
    }

    @Test func proposesTheVariantTheModelPrefers() async throws {
        let edits = try await SpellingVariants.proposedEdits(in: "ذهبت الى المدرسه", score: each { _, continuation in
            continuation.hasPrefix("المدرسة") ? -1 : -5
        })
        #expect(edits.map(\.edit.replacement) == ["ألى", "المدرسة"])
        #expect(edits.map(\.margin) == [0, 4])
    }
}

@Suite struct EditPlacement {
    @Test func placesEachStepInTheTextAsItIsThen() {
        let original = "teh 🐈 sat on teh mat"
        let edits = TextEdit.edits(from: original, to: "the 🐈 sat on the mat")
        let placed = EditPlayback.place(EditPlan.steps(for: edits, caret: 20), in: original, caret: 20)
        #expect(placed == [
            .moveCaret(by: -4, toUTF16: 17),
            .select(count: 3, utf16: 14..<17, expected: "teh"),
            .insert("the", caretUTF16: 17),
            .moveCaret(by: -13, toUTF16: 3),
            .select(count: 3, utf16: 0..<3, expected: "teh"),
            .insert("the", caretUTF16: 3),
            .moveCaret(by: 17, toUTF16: 21),
        ])
    }
}

/// Scores texts one at a time.
private func each(_ logprob: @escaping @Sendable (_ before: String, _ continuation: String) async throws -> Double) -> EditVerifier.Score {
    { before, continuations in
        var logprobs: [Double?] = []
        for continuation in continuations { logprobs.append(try await logprob(before, continuation)) }
        return logprobs
    }
}
