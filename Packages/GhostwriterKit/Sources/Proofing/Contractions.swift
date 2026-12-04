/// English contractions written without their apostrophe that are not words themselves.
public enum Contractions {
    /// Written form: the contraction and its expansion.
    static let written: [String: (contraction: String, expansion: String)] = [
        "doesnt": ("doesn't", "does not"), "dont": ("don't", "do not"), "isnt": ("isn't", "is not"),
        "didnt": ("didn't", "did not"), "wasnt": ("wasn't", "was not"), "couldnt": ("couldn't", "could not"),
        "shouldnt": ("shouldn't", "should not"), "wouldnt": ("wouldn't", "would not"), "arent": ("aren't", "are not"),
        "werent": ("weren't", "were not"), "hasnt": ("hasn't", "has not"), "havent": ("haven't", "have not"),
        "hadnt": ("hadn't", "had not"), "mustnt": ("mustn't", "must not"), "neednt": ("needn't", "need not"),
        "youre": ("you're", "you are"), "theyre": ("they're", "they are"), "im": ("I'm", "I am"), "ive": ("I've", "I have"),
        "youve": ("you've", "you have"), "weve": ("we've", "we have"), "theyve": ("they've", "they have"),
        "youll": ("you'll", "you will"), "theyll": ("they'll", "they will"), "itll": ("it'll", "it will"),
        "youd": ("you'd", "you would"), "theyd": ("they'd", "they would"), "thats": ("that's", "that is"),
        "whats": ("what's", "what is"), "theres": ("there's", "there is"), "heres": ("here's", "here is"),
        "wheres": ("where's", "where is"), "hes": ("he's", "he is"), "shes": ("she's", "she is"), "aint": ("ain't", "is not"),
    ]

    private static let wordEnds: Set<Character> = [".", ",", ";", ":", "!", "?"]

    /// Each such word in `text` with its apostrophe restored, when `language` is English; else none. A word between
    /// quotes, brackets or other symbols is left alone, and so is a capitalised one outside a sentence start (a name).
    public static func edits(in text: String, language: String?) -> [TextEdit] {
        guard isEnglish(language) else { return [] }
        let characters = Array(text)
        let curly = usesCurlyApostrophe(characters)
        return SpellCheck.tokens(in: characters).compactMap { token in
            let word = token.word
            guard word.allSatisfy(\.isLetter), !word.dropFirst().contains(where: \.isUppercase),
                  token.start == 0 || characters[token.start - 1].isWhitespace,
                  endsWord(token.end, in: characters),
                  let entry = written[word.lowercased()] else { return nil }
            let capitalised = word.first?.isUppercase == true
            if capitalised, !SpellCheck.isSentenceStart(token.start, in: characters) { return nil }
            return TextEdit(range: token.start..<token.end, original: word, replacement: styled(entry.contraction, capitalised: capitalised, curly: curly))
        }
    }

    /// Whether `replacement` writes the contraction `word` fixes, or its expansion, as the fix would: same case and
    /// apostrophe aside.
    static func isSameFix(_ replacement: String, for word: TextEdit) -> Bool {
        guard let entry = written[word.original.lowercased()] else { return false }
        let capitalised = word.original.first?.isUppercase == true
        let normalized = replacement.replacingOccurrences(of: "\u{2019}", with: "'")
        return normalized == styled(entry.contraction, capitalised: capitalised, curly: false)
            || normalized == styled(entry.expansion, capitalised: capitalised, curly: false)
    }

    private static func endsWord(_ offset: Int, in characters: [Character]) -> Bool {
        guard offset < characters.count, !characters[offset].isWhitespace else { return true }
        guard wordEnds.contains(characters[offset]) else { return false }
        return offset + 1 == characters.count || !(characters[offset + 1].isLetter || characters[offset + 1].isNumber)
    }

    static func isEnglish(_ language: String?) -> Bool {
        guard let language else { return false }
        return language == "en" || language.hasPrefix("en-") || language.hasPrefix("en_")
    }

    private static func usesCurlyApostrophe(_ characters: [Character]) -> Bool {
        characters.indices.dropFirst().dropLast().contains {
            characters[$0] == "\u{2019}" && characters[$0 - 1].isLetter && characters[$0 + 1].isLetter
        }
    }

    private static func styled(_ form: String, capitalised: Bool, curly: Bool) -> String {
        var result = capitalised ? form.prefix(1).uppercased() + form.dropFirst() : form
        if curly { result = String(result.map { $0 == "'" ? "\u{2019}" : $0 }) }
        return result
    }
}
