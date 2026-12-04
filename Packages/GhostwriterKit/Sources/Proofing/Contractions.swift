/// English contractions written without their apostrophe that are not words themselves.
public enum Contractions {
    static let written: [String: String] = [
        "doesnt": "doesn't", "dont": "don't", "isnt": "isn't", "didnt": "didn't", "wasnt": "wasn't",
        "couldnt": "couldn't", "shouldnt": "shouldn't", "wouldnt": "wouldn't", "arent": "aren't", "werent": "weren't",
        "hasnt": "hasn't", "havent": "haven't", "hadnt": "hadn't", "mustnt": "mustn't", "neednt": "needn't",
        "youre": "you're", "theyre": "they're", "im": "I'm", "ive": "I've", "youve": "you've", "weve": "we've",
        "theyve": "they've", "youll": "you'll", "theyll": "they'll", "itll": "it'll", "youd": "you'd", "theyd": "they'd",
        "thats": "that's", "whats": "what's", "theres": "there's", "heres": "here's", "wheres": "where's",
        "whos": "who's", "hes": "he's", "shes": "she's", "aint": "ain't",
    ]

    /// Each such word in `text` with its apostrophe restored, when `language` is English ("en" or "en-…"/"en_…"); else none.
    public static func edits(in text: String, language: String?) -> [TextEdit] {
        guard let language, language == "en" || language.hasPrefix("en-") || language.hasPrefix("en_") else { return [] }
        let characters = Array(text)
        let curly = characters.indices.dropFirst().dropLast().contains {
            characters[$0] == "\u{2019}" && characters[$0 - 1].isLetter && characters[$0 + 1].isLetter
        }
        return SpellCheck.tokens(in: characters).compactMap { token in
            let word = token.word
            guard word.allSatisfy(\.isLetter), !word.dropFirst().contains(where: \.isUppercase),
                  !SpellCheck.isGluedToSymbol(token, in: characters),
                  var contraction = written[word.lowercased()] else { return nil }
            if word.first?.isUppercase == true { contraction = contraction.prefix(1).uppercased() + contraction.dropFirst() }
            if curly { contraction = String(contraction.map { $0 == "'" ? "\u{2019}" : $0 }) }
            return TextEdit(range: token.start..<token.end, original: word, replacement: contraction)
        }
    }
}
