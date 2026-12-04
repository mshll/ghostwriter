import Testing
@testable import Proofing

@Suite struct ContractionFixes {
    @Test func restoresTheApostropheKeepingTheFirstLettersCase() {
        let edits = Contractions.edits(in: "Doesnt matter, im sure. Ive seen they dont care", language: "en")
        #expect(edits == [
            TextEdit(range: 0..<6, original: "Doesnt", replacement: "Doesn't"),
            TextEdit(range: 15..<17, original: "im", replacement: "I'm"),
            TextEdit(range: 24..<27, original: "Ive", replacement: "I've"),
            TextEdit(range: 38..<42, original: "dont", replacement: "don't"),
        ])
    }

    @Test func leavesRealWordsAlone() {
        let text = "We were sure its shell was ill, well, lets say the id cant fit and the wont stays, whos car"
        #expect(Contractions.edits(in: text, language: "en").isEmpty)
    }

    @Test func onlyInEnglish() {
        for language in ["en", "en-GB", "en_US"] {
            #expect(Contractions.edits(in: "they dont", language: language).count == 1, "\(language)")
        }
        for language in ["fr", "eng", nil] {
            #expect(Contractions.edits(in: "le livre dont je parle", language: language).isEmpty, "\(language ?? "nil")")
        }
    }

    @Test func usesTheCurlyApostropheWhenTheTextDoes() {
        #expect(Contractions.edits(in: "It\u{2019}s late and I dont know", language: "en").map(\.replacement) == ["don\u{2019}t"])
        #expect(Contractions.edits(in: "\u{2018}fine\u{2019} I dont know", language: "en").map(\.replacement) == ["don't"])
    }

    @Test func leavesWordsGluedToSymbolsAlone() {
        #expect(Contractions.edits(in: "@dont dont_x file.dont #dont dont.txt (im) {\"dont\": true} x=dont", language: "en").isEmpty)
    }

    @Test func leavesCapitalisedWordsOutsideASentenceStartAlone() {
        #expect(Contractions.edits(in: "Jony Ive designed it with Arent Fox", language: "en").isEmpty)
    }
}
