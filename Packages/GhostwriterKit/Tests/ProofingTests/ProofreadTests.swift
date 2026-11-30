import Testing
@testable import Proofing

@Suite struct ProofreadEdits {
    @Test func replacesFromTheFirstChangeToTheCaret() {
        let proofread = Proofread(original: "I recieve teh mail", corrected: "I receive the mail")
        #expect(proofread.deleteCount == 13)
        #expect(proofread.insertion == "eive the mail")
    }

    @Test func replacementStartsAtTheFirstChangedWord() {
        let proofread = Proofread(original: "I recieve teh mail", corrected: "I receive the mail")
        #expect(proofread.replacement.text == "receive the mail")
        #expect(proofread.replacement.deleteCount == 16)
        let atWordStart = Proofread(original: "I got teh mail", corrected: "I got the mail")
        #expect(atWordStart.replacement.text == "the mail")
        #expect(atWordStart.replacement.deleteCount == 8)
    }

    @Test func revertingRestoresTheOriginal() {
        let proofread = Proofread(original: "their going home", corrected: "they're going home")
        let reverted = proofread.reverted
        #expect(reverted.deleteCount == proofread.corrected.count - 3)
        #expect(String(proofread.corrected.dropLast(reverted.deleteCount)) + reverted.insertion == proofread.original)
    }

    @Test func countsGraphemeClustersNotScalars() {
        let proofread = Proofread(original: "nice 👍🏽 teh", corrected: "nice 👍🏽 the")
        #expect(proofread.deleteCount == 2)
        #expect(proofread.insertion == "he")
    }

    @Test func unchangedTextNeedsNoEdit() {
        let proofread = Proofread(original: "All good.", corrected: "All good.")
        #expect(proofread.isUnchanged)
        #expect(proofread.deleteCount == 0)
        #expect(proofread.insertion.isEmpty)
    }

    @Test func modelOutputKeepsTheOriginalWhitespace() {
        let proofread = Proofread(original: "  teh cat \n", modelOutput: "The cat.")
        #expect(proofread.corrected == "  The cat. \n")
    }
}

@Suite struct ProofreadUndo {
    private let fix = Proofread(original: "I saw teh", corrected: "I saw the")

    @Test func revertsWhileTheCorrectionEndsTheText() {
        #expect(fix.canRevert(textBefore: "Yesterday I saw the", selectedText: ""))
    }

    @Test func refusesAfterTextFollowsTheCorrection() {
        #expect(!fix.canRevert(textBefore: "Yesterday I saw the cat", selectedText: ""))
    }

    @Test func refusesAfterTheCaretMovedElsewhere() {
        #expect(!fix.canRevert(textBefore: "Yesterday", selectedText: ""))
    }

    @Test func refusesWhileTextIsSelected() {
        #expect(!fix.canRevert(textBefore: "Yesterday I saw the", selectedText: "the"))
    }

    @Test func refusesWhenAMarkJoinsTheLastLetter() {
        #expect(!fix.canRevert(textBefore: "Yesterday I saw the\u{301}", selectedText: ""))
    }
}

@Suite struct ProofreadRewrites {
    @Test func flagsRewrites() {
        #expect(Proofread(original: "can you send me the file", corrected: "Sure, here is the file you asked for").rewritesTooMuch)
        #expect(Proofread(original: "whats the capital of france", corrected: "The capital of France is Paris.").rewritesTooMuch)
    }

    @Test func allowsManyFixesInASloppySentence() {
        let proofread = Proofread(
            original: "i recieve teh mail yesterday and it were late",
            corrected: "I received the mail yesterday, and it was late."
        )
        #expect(!proofread.rewritesTooMuch)
    }

    @Test func allowsFewFixesInShortText() {
        #expect(!Proofread(original: "teh cat", corrected: "the cat.").rewritesTooMuch)
    }
}
